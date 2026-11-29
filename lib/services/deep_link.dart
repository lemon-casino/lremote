import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'link_builder.dart';

/// 深链导入（P4-1，开发计划 20261115-0901）。
///
/// 原生侧（MainActivity）把 VIEW intent 的 dataString 经
/// MethodChannel('zremote/deeplink') 送上来：冷启动走 `initial` 拉取，
/// 热启动（singleTop onNewIntent）走 `onLink` 推送。
class DeepLinkService {
  static const MethodChannel _channel = MethodChannel('zremote/deeplink');
  static final List<void Function(String)> _listeners = [];

  /// 冷启动 intent 里的链接；无 / 平台未实现 / 非深链启动时返回 null。
  static Future<String?> initialLink() async {
    try {
      return await _channel.invokeMethod<String>('initial');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 热启动链接回调；测试环境可重复注册（后注册者也会收到）。
  static void listen(void Function(String) onLink) {
    _listeners.add(onLink);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onLink' && call.arguments is String) {
        for (final cb in List.of(_listeners)) {
          cb(call.arguments as String);
        }
      }
      return null;
    });
  }

  static void unlisten(void Function(String) onLink) {
    _listeners.remove(onLink);
    if (_listeners.isEmpty) _channel.setMethodCallHandler(null);
  }

  /// 仅测试用：清空 listen 注册的回调。
  @visibleForTesting
  static void resetListenersForTest() => _listeners.clear();
}

/// Extracts a valid LCode invitation without changing its fragment.
String? extractRemoteLink(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;

  if (uri.scheme == 'https') {
    return LinkBuilder.parse(trimmed) == null ? null : trimmed;
  }
  if (uri.scheme != 'zrsong' ||
      uri.host != 'import' ||
      uri.path.isNotEmpty ||
      uri.authority.contains('@') ||
      uri.hasPort ||
      uri.hasFragment) {
    return null;
  }
  try {
    final targets = uri.queryParametersAll['url'];
    if (targets == null || targets.length != 1) return null;
    final target = targets.single.trim();
    return LinkBuilder.parse(target) == null ? null : target;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}
