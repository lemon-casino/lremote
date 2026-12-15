import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../state/proxy_settings.dart';

/// Local HTTP CONNECT entry for one WebView room's upstream proxy.
final class DeviceProxyRelay {
  DeviceProxyRelay._(this._server, this._proxy, this._target);

  static const _maxConnections = 64;

  final ServerSocket _server;
  final ProxySettings _proxy;
  final _Target _target;
  final _connections = <_Connection>{};
  bool _closing = false;
  Future<void>? _closed;

  int get port => _server.port;
  bool get isClosed => _closing;

  static Future<DeviceProxyRelay> start(
    ProxySettings settings,
    Uri worker,
  ) async {
    if (!settings.isValid) {
      throw const FormatException('Invalid proxy settings');
    }
    final target = _Target.fromWorker(worker);
    final server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      backlog: _maxConnections,
    );
    final relay = DeviceProxyRelay._(server, settings, target);
    server.listen(
      relay._accept,
      onError: (Object _) => unawaited(relay.close()),
    );
    return relay;
  }

  void _accept(Socket client) {
    if (_closing || _connections.length >= _maxConnections) {
      client.destroy();
      return;
    }
    final connection = _Connection(client, _proxy, _target);
    _connections.add(connection);
    unawaited(
      connection.run().whenComplete(() {
        _connections.remove(connection);
      }),
    );
  }

  Future<void> close() => _closed ??= _close();

  Future<void> _close() async {
    _closing = true;
    final connections = _connections.toList(growable: false);
    _connections.clear();
    for (final connection in connections) {
      connection.dispose();
    }
    await _server.close();
  }
}

final class _Target {
  _Target(this.host, this.port, this.address);

  final String host;
  final int port;
  final InternetAddress? address;

  static final _dnsName = RegExp(r'^[A-Za-z0-9._-]+$');

  static _Target fromWorker(Uri worker) {
    final host = worker.host.toLowerCase();
    final address = InternetAddress.tryParse(host);
    if (worker.scheme != 'https' ||
        worker.userInfo.isNotEmpty ||
        !worker.hasAuthority ||
        worker.port <= 0 ||
        worker.port > 65535 ||
        (address == null && (host.length > 255 || !_dnsName.hasMatch(host)))) {
      throw const FormatException('Invalid Worker origin');
    }
    return _Target(host, worker.port, address);
  }

  String get authority => address?.type == InternetAddressType.IPv6
      ? '[$host]:$port'
      : '$host:$port';

  List<int> get socksAddress {
    final address = this.address;
    if (address != null) {
      return [
        address.type == InternetAddressType.IPv4 ? 1 : 4,
        ...address.rawAddress,
      ];
    }
    return [3, host.length, ...ascii.encode(host)];
  }
}

final class _Connection {
  _Connection(this._client, this._proxy, this._target);

  static const _handshakeTimeout = Duration(seconds: 15);
  static final _requestLine = RegExp(r'^CONNECT ([^ ]+) HTTP/1\.[01]$');
  static final _responseLine = RegExp(r'^HTTP/1\.[01] ([0-9]{3})(?: |$)');

  final Socket _client;
  final ProxySettings _proxy;
  final _Target _target;
  ConnectionTask<Socket>? _pending;
  Socket? _upstream;
  bool _disposed = false;

  Future<void> run() async {
    final timeout = Timer(_handshakeTimeout, dispose);
    var established = false;
    try {
      final clientInput = _SocketInput(_client);
      final request = _requestLine.firstMatch(
        await clientInput.readStartLine(),
      );
      if (request == null) {
        await _reject('400 Bad Request');
        return;
      }
      if (request.group(1)!.toLowerCase() != _target.authority) {
        await _reject('403 Forbidden');
        return;
      }

      final upstream = await _connectUpstream();
      final upstreamInput = _SocketInput(upstream);
      if (_proxy.kind == ProxyKind.socks5) {
        await _connectSocks(upstream, upstreamInput);
      } else {
        await _connectHttp(upstream, upstreamInput);
      }

      _client.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
      await _client.flush();
      established = true;
      timeout.cancel();
      await Future.wait([
        _copy(clientInput, upstream),
        _copy(upstreamInput, _client),
      ], eagerError: true);
    } catch (_) {
      if (!_disposed && !established) {
        await _reject('502 Bad Gateway');
      }
    } finally {
      timeout.cancel();
      dispose();
    }
  }

  Future<Socket> _connectUpstream() async {
    final host = ProxySettings.normalizeHost(_proxy.host);
    final task = _proxy.kind == ProxyKind.https
        ? await SecureSocket.startConnect(
            host,
            _proxy.port,
            supportedProtocols: const ['http/1.1'],
          )
        : await Socket.startConnect(host, _proxy.port);
    if (_disposed) {
      // Observe the task's completion before cancelling it so its failure
      // cannot escape the connection's error handling.
      unawaited(
        task.socket.then((socket) => socket.destroy(), onError: (Object _) {}),
      );
      task.cancel();
      throw const _ProxyFailure();
    }
    _pending = task;
    final Socket socket;
    try {
      socket = await task.socket;
    } finally {
      _pending = null;
    }
    if (_disposed) {
      socket.destroy();
      throw const _ProxyFailure();
    }
    return _upstream = socket;
  }

  Future<void> _connectHttp(Socket upstream, _SocketInput input) async {
    final authorization = _proxy.username.isEmpty
        ? null
        : base64Encode(utf8.encode('${_proxy.username}:${_proxy.password}'));
    upstream.add(
      ascii.encode(
        [
          'CONNECT ${_target.authority} HTTP/1.1',
          'Host: ${_target.authority}',
          if (authorization != null)
            'Proxy-Authorization: Basic $authorization',
          '',
          '',
        ].join('\r\n'),
      ),
    );
    await upstream.flush();
    for (var response = 0; response < 4; response++) {
      final matched = _responseLine.firstMatch(await input.readStartLine());
      final code = int.tryParse(matched?.group(1) ?? '') ?? 0;
      if (code >= 200 && code < 300) return;
      if (code < 100 || code >= 200) break;
    }
    throw const _ProxyFailure();
  }

  Future<void> _connectSocks(Socket upstream, _SocketInput input) async {
    final username = _proxy.username;
    final password = _proxy.password;
    final method = username.isEmpty ? 0 : 2;
    upstream.add([5, 1, method]);
    await upstream.flush();
    final greeting = await input.readBytes(2);
    if (greeting[0] != 5 || greeting[1] != method) throw const _ProxyFailure();

    if (method == 2) {
      final user = utf8.encode(username);
      final secret = utf8.encode(password);
      upstream.add([1, user.length, ...user, secret.length, ...secret]);
      await upstream.flush();
      final reply = await input.readBytes(2);
      if (reply[0] != 1 || reply[1] != 0) throw const _ProxyFailure();
    }

    upstream.add([
      5,
      1,
      0,
      ..._target.socksAddress,
      _target.port >> 8,
      _target.port & 255,
    ]);
    await upstream.flush();
    final reply = await input.readBytes(4);
    if (reply[0] != 5 || reply[1] != 0 || reply[2] != 0) {
      throw const _ProxyFailure();
    }
    final length = switch (reply[3]) {
      1 => 4,
      3 => (await input.readBytes(1)).single,
      4 => 16,
      _ => throw const _ProxyFailure(),
    };
    await input.readBytes(length + 2);
  }

  Future<void> _reject(String status) async {
    try {
      _client.add(
        ascii.encode(
          'HTTP/1.1 $status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
        ),
      );
      await _client.flush();
    } catch (_) {
      // The local connection may already be closed.
    }
  }

  static Future<void> _copy(_SocketInput source, Socket destination) async {
    await destination.addStream(source.remaining());
    await destination.close();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _client.destroy();
    _upstream?.destroy();
    _pending?.cancel();
  }
}

final class _ProxyFailure implements Exception {
  const _ProxyFailure();
}

/// Reads only handshake bytes, retaining any coalesced tunnel payload.
final class _SocketInput {
  _SocketInput(Socket socket) : _stream = StreamIterator(socket);

  static const _headerLimit = 16384;
  static const _endOfHeaders = [13, 10, 13, 10];

  final StreamIterator<Uint8List> _stream;
  Uint8List _chunk = Uint8List(0);
  int _offset = 0;

  Future<void> _fill() async {
    if (_offset < _chunk.length) return;
    if (!await _stream.moveNext()) throw const _ProxyFailure();
    _chunk = _stream.current;
    _offset = 0;
  }

  Future<String> readStartLine() async {
    final line = BytesBuilder(copy: false);
    var seen = 0;
    var matched = 0;
    var firstLineEnded = false;
    while (seen < _headerLimit) {
      await _fill();
      while (_offset < _chunk.length && seen < _headerLimit) {
        final byte = _chunk[_offset++];
        seen++;
        if (!firstLineEnded) {
          if (matched == 1) {
            if (byte != 10) throw const _ProxyFailure();
            firstLineEnded = true;
          } else if (byte != 13) {
            if (byte < 32 || byte > 126) throw const _ProxyFailure();
            line.addByte(byte);
          }
        }
        matched = byte == _endOfHeaders[matched]
            ? matched + 1
            : byte == 13
            ? 1
            : 0;
        if (matched == _endOfHeaders.length) {
          return latin1.decode(line.takeBytes());
        }
      }
    }
    throw const _ProxyFailure();
  }

  Future<Uint8List> readBytes(int length) async {
    final bytes = Uint8List(length);
    var filled = 0;
    while (filled < length) {
      await _fill();
      final available = _chunk.length - _offset;
      final needed = length - filled;
      final count = available < needed ? available : needed;
      bytes.setRange(filled, filled + count, _chunk, _offset);
      filled += count;
      _offset += count;
    }
    return bytes;
  }

  Stream<Uint8List> remaining() async* {
    try {
      if (_offset < _chunk.length) {
        yield Uint8List.sublistView(_chunk, _offset);
      }
      while (await _stream.moveNext()) {
        yield _stream.current;
      }
    } finally {
      await _stream.cancel();
    }
  }
}
