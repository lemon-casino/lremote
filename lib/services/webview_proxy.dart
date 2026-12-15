import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as webview;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/proxy_settings.dart';
import 'device_proxy_relay.dart';
import 'platform_caps.dart';

typedef WebViewProxyRoute = ({
  Uri worker,
  ProxyKind kind,
  String host,
  int port,
  String username,
  String password,
});

final webViewProxyProvider = Provider<WebViewProxy>((ref) => WebViewProxy());

/// Changes the shared native WebView route after the previous view is removed.
class WebViewProxy {
  static const _channel = MethodChannel('llink/webview-proxy');
  DeviceProxyRelay? _relay;
  bool _overrideNeedsClear = false;

  bool get isRelayClosed => _relay?.isClosed ?? false;

  Future<void> apply(WebViewProxyRoute? route) async {
    final previous = _relay;
    _relay = null;
    await previous?.close();
    if (_overrideNeedsClear) {
      await _setNative(null);
      _overrideNeedsClear = false;
    }
    if (route == null) return;

    final relay = await DeviceProxyRelay.start(
      ProxySettings(
        kind: route.kind,
        host: route.host,
        port: route.port,
        username: route.username,
        password: route.password,
      ),
      route.worker,
    );
    try {
      _overrideNeedsClear = true;
      await _setNative(relay.port);
      _relay = relay;
    } on UnsupportedError {
      _overrideNeedsClear = false;
      await relay.close();
      rethrow;
    } catch (_) {
      await relay.close();
      rethrow;
    }
  }

  Future<void> _setNative(int? port) async {
    if (PlatformCaps.isAndroid) {
      final supported = await webview.WebViewFeature.isFeatureSupported(
        webview.WebViewFeature.PROXY_OVERRIDE,
      );
      if (!supported) throw UnsupportedError('WebView proxy unavailable');
      final controller = webview.ProxyController.instance();
      if (port == null) {
        await controller.clearProxyOverride();
      } else {
        await controller.setProxyOverride(
          settings: webview.ProxySettings(
            proxyRules: [webview.ProxyRule(url: 'http://127.0.0.1:$port')],
            removeImplicitRules: true,
          ),
        );
      }
      return;
    }
    if (PlatformCaps.isIOS || PlatformCaps.isOhos) {
      final applied = await _channel.invokeMethod<bool>('set', {'port': port});
      if (applied == true) return;
    }
    throw UnsupportedError('WebView proxy unavailable');
  }
}
