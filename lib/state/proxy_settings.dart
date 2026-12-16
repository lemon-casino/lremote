import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage_ohos/flutter_secure_storage_ohos.dart';

enum ProxyKind { http, https, socks5 }

final class ProxySettings {
  const ProxySettings({
    this.enabled = false,
    this.kind = ProxyKind.http,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
    this.deviceIds = const {},
  });

  final bool enabled;
  final ProxyKind kind;
  final String host;
  final int port;
  final String username;
  final String password;
  final Set<String> deviceIds;

  static final _dnsName = RegExp(
    r'^[a-z0-9_-]+(\.[a-z0-9_-]+)*\.?$',
    caseSensitive: false,
  );
  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  static String normalizeHost(String input) {
    final host = input.trim();
    if (host.startsWith('[') && host.endsWith(']')) {
      final address = host.substring(1, host.length - 1);
      if (InternetAddress.tryParse(address)?.type == InternetAddressType.IPv6) {
        return address;
      }
    }
    return host;
  }

  bool get hasValidAddress {
    final address = normalizeHost(host);
    return port > 0 &&
        port <= 65535 &&
        (InternetAddress.tryParse(address) != null ||
            (address.length <= 253 && _dnsName.hasMatch(address)));
  }

  bool get hasValidCredentials {
    if (username.isEmpty) return password.isEmpty;
    if (_control.hasMatch(username) || _control.hasMatch(password)) {
      return false;
    }
    if (kind == ProxyKind.socks5) {
      return password.isNotEmpty &&
          utf8.encode(username).length <= 255 &&
          utf8.encode(password).length <= 255;
    }
    return !username.contains(':');
  }

  bool get isValid => hasValidAddress && hasValidCredentials;

  bool appliesTo(String id) => enabled && deviceIds.contains(id);

  /// Parses `socks5://[user:pass@]host:port`, `http(s)://...`, or `host:port`.
  static ProxySettings? tryParseUri(
    String raw, {
    ProxyKind defaultKind = ProxyKind.http,
    bool enabled = true,
    Set<String> deviceIds = const {},
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > 512 || _control.hasMatch(trimmed)) {
      return null;
    }

    final hasScheme = trimmed.contains('://');
    final candidateText = hasScheme ? trimmed : 'http://$trimmed';
    final uri = Uri.tryParse(candidateText);
    if (uri == null || !uri.hasPort || uri.host.isEmpty) return null;
    if (uri.hasQuery || uri.hasFragment) return null;
    if (uri.path.isNotEmpty && uri.path != '/') return null;

    final ProxyKind kind;
    if (!hasScheme) {
      kind = defaultKind;
    } else {
      switch (uri.scheme.toLowerCase()) {
        case 'http':
          kind = ProxyKind.http;
        case 'https':
          kind = ProxyKind.https;
        case 'socks5' || 'socks5h' || 'socks':
          kind = ProxyKind.socks5;
        default:
          return null;
      }
    }

    var username = '';
    var password = '';
    if (uri.userInfo.isNotEmpty) {
      final colon = uri.userInfo.indexOf(':');
      try {
        if (colon < 0) {
          username = Uri.decodeComponent(uri.userInfo);
        } else {
          username = Uri.decodeComponent(uri.userInfo.substring(0, colon));
          password = Uri.decodeComponent(uri.userInfo.substring(colon + 1));
        }
      } on ArgumentError {
        return null;
      }
    }

    final parsed = ProxySettings(
      enabled: enabled,
      kind: kind,
      host: normalizeHost(uri.host),
      port: uri.port,
      username: username,
      password: password,
      deviceIds: Set.unmodifiable(deviceIds),
    );
    return parsed.isValid ? parsed : null;
  }

  factory ProxySettings._fromJson(Map<String, dynamic> json) => ProxySettings(
    enabled: json['enabled'] as bool,
    kind: ProxyKind.values.byName(json['kind'] as String),
    host: json['host'] as String,
    port: json['port'] as int,
    username: json['username'] as String,
    password: json['password'] as String,
    deviceIds: Set.unmodifiable((json['deviceIds'] as List).cast<String>()),
  );

  Map<String, dynamic> _toJson() => {
    'enabled': enabled,
    'kind': kind.name,
    'host': normalizeHost(host),
    'port': port,
    'username': username,
    'password': password,
    'deviceIds': deviceIds.toList(),
  };
}

final proxySettingsProvider =
    AsyncNotifierProvider<ProxySettingsNotifier, ProxySettings>(
      ProxySettingsNotifier.new,
    );

class ProxySettingsNotifier extends AsyncNotifier<ProxySettings> {
  static const _storage = FlutterSecureStorage();
  static const _key = 'llink.webview.proxy';
  Future<void> _writes = Future.value();

  @override
  Future<ProxySettings> build() async {
    final stored = await _storage.read(key: _key);
    if (stored == null) return const ProxySettings();
    try {
      return ProxySettings._fromJson(
        jsonDecode(stored) as Map<String, dynamic>,
      );
    } catch (_) {
      throw const FormatException('Invalid saved proxy settings');
    }
  }

  Future<void> save(ProxySettings settings) {
    if (settings.enabled && !settings.isValid) {
      return Future.error(const FormatException('Invalid proxy settings'));
    }
    final json = settings._toJson();
    final result = _writes.then((_) async {
      // Publish only after the entire configuration is persisted.
      await _storage.write(key: _key, value: jsonEncode(json));
      if (ref.mounted) state = AsyncData(ProxySettings._fromJson(json));
    });
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
