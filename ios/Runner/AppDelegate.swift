import Flutter
import Network
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = registrar(forPlugin: "LLinkWebViewProxy") {
      let channel = FlutterMethodChannel(
        name: "llink/webview-proxy",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        guard call.method == "set" else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(Self.setWebViewProxy(call.arguments))
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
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
