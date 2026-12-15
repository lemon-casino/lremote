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
  WebViewProxy({
    MethodChannel? iosOrOhosChannel,
    MethodChannel? androidProxyChannel,
    Future<bool> Function()? androidProxySupported,
  }) : _channel = iosOrOhosChannel ?? _defaultChannel,
       _androidProxyChannel =
           androidProxyChannel ?? _defaultAndroidProxyChannel,
       _androidProxySupported = androidProxySupported;

  static const _defaultChannel = MethodChannel('llink/webview-proxy');
  static const _defaultAndroidProxyChannel = MethodChannel(
    'com.pichillilorenzo/flutter_inappwebview_proxycontroller',
  );

  final MethodChannel _channel;
  final MethodChannel _androidProxyChannel;
  final Future<bool> Function()? _androidProxySupported;

  DeviceProxyRelay? _relay;
  bool _overrideNeedsClear = false;

  bool get isRelayClosed => _relay?.isClosed ?? false;
  ProxyRelayStats? get relayStats => _relay?.stats;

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
      final supported =
          await (_androidProxySupported?.call() ??
              webview.WebViewFeature.isFeatureSupported(
                webview.WebViewFeature.PROXY_OVERRIDE,
              ));
      if (!supported) throw UnsupportedError('WebView proxy unavailable');
      // flutter_inappwebview's AndroidProxyController discards the boolean
      // return value from ProxyManager.java (which returns false if
      // ProxyController is unavailable). Call the plugin channel directly and
      // fail closed unless native confirms true.
      if (port == null) {
        final cleared = await _androidProxyChannel.invokeMethod<bool>(
          'clearProxyOverride',
          const <String, dynamic>{},
        );
        if (cleared == false) {
          throw UnsupportedError('WebView proxy clear rejected');
        }
      } else {
        final settings = webview.ProxySettings(
          proxyRules: [webview.ProxyRule(url: 'http://127.0.0.1:$port')],
          removeImplicitRules: true,
        );
        final applied = await _androidProxyChannel.invokeMethod<bool>(
          'setProxyOverride',
          <String, dynamic>{'settings': settings.toMap()},
        );
        if (applied != true) {
          throw UnsupportedError('WebView proxy override rejected');
        }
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
