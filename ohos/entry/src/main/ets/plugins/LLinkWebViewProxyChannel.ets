import { BinaryMessenger, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { webview } from '@kit.ArkWeb';
import { deviceInfo } from '@kit.BasicServicesKit';

export class LLinkWebViewProxyChannel implements MethodCallHandler {
  register(messenger: BinaryMessenger): void {
    const channel = new MethodChannel(messenger, 'llink/webview-proxy');
    channel.setMethodCallHandler(this);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'set') {
      result.notImplemented();
      return;
    }

    const port = call.argument('port') as number | null | undefined;
    const clearing = port === null || port === undefined;
    if (deviceInfo.sdkApiVersion < 15 || !canIUse('SystemCapability.Web.Webview.Core')) {
      result.success(clearing);
      return;
    }

    try {
      if (port === null || port === undefined) {
        webview.ProxyController.removeProxyOverride(() => result.success(true));
        return;
      }
      if (!Number.isInteger(port) || port < 1 || port > 65535) {
        result.success(false);
        return;
      }

      const config = new webview.ProxyConfig();
      config.clearImplicitRules();
      config.insertProxyRule(`http://127.0.0.1:${port}`, webview.ProxySchemeFilter.MATCH_ALL_SCHEMES);
      // The next WebView may load only after ArkWeb applies the override.
      webview.ProxyController.applyProxyOverride(config, () => result.success(true));
    } catch (_) {
      result.success(false);
    }
  }
}
