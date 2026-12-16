import Flutter
import Network
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, PHPickerViewControllerDelegate {
  private var pendingImageResult: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = registrar(forPlugin: "LLinkWebViewProxy") {
      let proxyChannel = FlutterMethodChannel(
        name: "llink/webview-proxy",
        binaryMessenger: registrar.messenger()
      )
      proxyChannel.setMethodCallHandler { call, result in
        guard call.method == "set" else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(Self.setWebViewProxy(call.arguments))
      }
    }
    if let appRegistrar = registrar(forPlugin: "ZRemoteAppChannel") {
      let appChannel = FlutterMethodChannel(
        name: "zremote/app",
        binaryMessenger: appRegistrar.messenger()
      )
      appChannel.setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "openAppSettings":
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:]) { _ in
              result(nil)
            }
          } else {
            result(nil)
          }
        case "pickImage":
          self?.presentImagePicker(result: result)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func presentImagePicker(result: @escaping FlutterResult) {
    guard pendingImageResult == nil,
      let presenter = window?.rootViewController
    else {
      result(nil)
      return
    }
    var config = PHPickerConfiguration()
    config.filter = .images
    config.selectionLimit = 1
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    pendingImageResult = result
    presenter.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let callback = pendingImageResult else { return }
    pendingImageResult = nil
    guard let provider = results.first?.itemProvider,
      provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    else {
      callback(nil)
      return
    }
    provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
      var copiedPath: String?
      if let src = url {
        let dest = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("qr_album_pick.img")
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.copyItem(at: src, to: dest)) != nil {
          copiedPath = dest.path
        }
      }
      DispatchQueue.main.async {
        callback(copiedPath)
      }
    }
  }

  private static func setWebViewProxy(_ arguments: Any?) -> Bool {
    if let arguments, !(arguments is NSNull), !(arguments is [String: Any]) {
      return false
    }
    let value = (arguments as? [String: Any])?["port"]
    let clearing = value == nil || value is NSNull
    guard #available(iOS 17.0, *) else { return clearing }

    // flutter_inappwebview's persistent views use this shared store.
    let dataStore = WKWebsiteDataStore.default()
    if clearing {
      dataStore.proxyConfigurations = []
      return true
    }
    guard let port = value as? Int, port > 0,
      let rawPort = UInt16(exactly: port), let endpointPort = NWEndpoint.Port(rawValue: rawPort)
    else { return false }

    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: endpointPort)
    var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
    proxy.allowFailover = false
    dataStore.proxyConfigurations = [proxy]
    return true
  }
}
