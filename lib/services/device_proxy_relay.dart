import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../state/proxy_settings.dart';

/// Live telemetry snapshot for the active local CONNECT relay.
final class ProxyRelayStats {
  const ProxyRelayStats({
    this.activeConnections = 0,
    this.totalConnections = 0,
    this.failedConnections = 0,
    this.lastHandshakeMs,
    this.isolated = false,
  });

  final int activeConnections;
  final int totalConnections;
  final int failedConnections;
  final int? lastHandshakeMs;
  final bool isolated;
}

/// Local HTTP CONNECT entry for one WebView room's upstream proxy.
///
/// HTTP and SOCKS5 relays run in a dedicated background [Isolate] so socket
/// forwarding never contends with Flutter UI frames or WebView bootstrap work.
/// HTTPS relays run in the caller isolate to share [SecurityContext.defaultContext]
/// certificate trust, using the same low-latency TCP_NODELAY and direct-pipe engine.
final class DeviceProxyRelay {
  DeviceProxyRelay._local(_RelayEngine engine)
    : _localEngine = engine,
      port = engine.port,
      _isolate = null,
      _commandPort = null,
      _eventPort = null,
      _exitPort = null,
      _closedAck = null {
    _stats = engine.stats;
  }

  DeviceProxyRelay._isolated({
    required this.port,
    required Isolate isolate,
    required SendPort commandPort,
    required ReceivePort eventPort,
    required ReceivePort exitPort,
    required Completer<void> closedAck,
  }) : _localEngine = null,
       _isolate = isolate,
       _commandPort = commandPort,
       _eventPort = eventPort,
       _exitPort = exitPort,
       _closedAck = closedAck {
    _stats = const ProxyRelayStats(isolated: true);
  }

  static const _maxConnections = 64;

  final int port;
  final _RelayEngine? _localEngine;
  final Isolate? _isolate;
  final SendPort? _commandPort;
  final ReceivePort? _eventPort;
  final ReceivePort? _exitPort;
  final Completer<void>? _closedAck;

  ProxyRelayStats _stats = const ProxyRelayStats();
  bool _closing = false;
  Future<void>? _closed;

  bool get isClosed => _closing || (_localEngine?.isClosed ?? false);
  ProxyRelayStats get stats => _localEngine?.stats ?? _stats;

  static Future<DeviceProxyRelay> start(
    ProxySettings settings,
    Uri worker,
  ) async {
    if (!settings.isValid) {
      throw const FormatException('Invalid proxy settings');
    }
    final target = _Target.fromWorker(worker);
    if (settings.kind == ProxyKind.https) {
      final engine = await _RelayEngine.start(
        settings: settings,
        target: target,
        isolated: false,
      );
      return DeviceProxyRelay._local(engine);
    }

    final eventPort = ReceivePort();
    final exitPort = ReceivePort();
    final ready = Completer<({int port, SendPort commandPort})>();
    final closedAck = Completer<void>();
    late final DeviceProxyRelay relay;
    var initialized = false;

    eventPort.listen((message) {
      if (message is Map) {
        final type = message['type'];
        if (type == 'ready' && !ready.isCompleted) {
          ready.complete((
            port: message['port'] as int,
            commandPort: message['commandPort'] as SendPort,
          ));
        } else if (type == 'error' && !ready.isCompleted) {
          ready.completeError(
            SocketException(message['message'] as String? ?? 'Relay failed'),
          );
        } else if (type == 'stats' && initialized) {
          relay._stats = ProxyRelayStats(
            activeConnections: message['active'] as int,
            totalConnections: message['total'] as int,
            failedConnections: message['failed'] as int,
            lastHandshakeMs: message['handshakeMs'] as int?,
            isolated: true,
          );
        } else if (type == 'closed') {
          if (initialized) relay._closing = true;
          if (!closedAck.isCompleted) closedAck.complete();
        }
      }
    });

    exitPort.listen((_) {
      if (initialized) relay._closing = true;
      if (!ready.isCompleted) {
        ready.completeError(const SocketException('Relay isolate exited'));
      }
      if (!closedAck.isCompleted) closedAck.complete();
    });

    final Isolate isolate;
    try {
      isolate = await Isolate.spawn(
        _relayIsolateMain,
        (
          replyPort: eventPort.sendPort,
          kindIndex: settings.kind.index,
          host: settings.host,
          port: settings.port,
          username: settings.username,
          password: settings.password,
          workerUrl: worker.toString(),
        ),
        onExit: exitPort.sendPort,
        debugName: 'llink-proxy-relay',
      );
    } catch (_) {
      eventPort.close();
      exitPort.close();
      rethrow;
    }

    final ({int port, SendPort commandPort}) started;
    try {
      started = await ready.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      eventPort.close();
      exitPort.close();
      rethrow;
    }

    relay = DeviceProxyRelay._isolated(
      port: started.port,
      isolate: isolate,
      commandPort: started.commandPort,
      eventPort: eventPort,
      exitPort: exitPort,
      closedAck: closedAck,
    );
    initialized = true;
    return relay;
  }

  Future<void> close() => _closed ??= _close();

  Future<void> _close() async {
    _closing = true;
    final local = _localEngine;
    if (local != null) {
      await local.close();
      return;
    }
    try {
      _commandPort?.send('close');
      await _closedAck?.future.timeout(const Duration(seconds: 2));
    } catch (_) {
      // Force terminate below if the isolate did not acknowledge shutdown.
    } finally {
      _isolate?.kill(priority: Isolate.immediate);
      _eventPort?.close();
      _exitPort?.close();
    }
  }
}

typedef _RelayIsolateArgs = ({
  SendPort replyPort,
  int kindIndex,
  String host,
  int port,
  String username,
  String password,
  String workerUrl,
});

Future<void> _relayIsolateMain(_RelayIsolateArgs args) async {
  final commandPort = ReceivePort();
  _RelayEngine? engine;
  try {
    final settings = ProxySettings(
      kind: ProxyKind.values[args.kindIndex],
      host: args.host,
      port: args.port,
      username: args.username,
      password: args.password,
    );
    final target = _Target.fromWorker(Uri.parse(args.workerUrl));
    engine = await _RelayEngine.start(
      settings: settings,
      target: target,
      isolated: true,
      onStats: (stats) {
        args.replyPort.send({
          'type': 'stats',
          'active': stats.activeConnections,
          'total': stats.totalConnections,
          'failed': stats.failedConnections,
          'handshakeMs': stats.lastHandshakeMs,
        });
      },
      onClosed: () {
        args.replyPort.send({'type': 'closed'});
        commandPort.close();
      },
    );
    args.replyPort.send({
      'type': 'ready',
      'port': engine.port,
      'commandPort': commandPort.sendPort,
    });
    await for (final message in commandPort) {
      if (message == 'close') {
        await engine.close();
        break;
      }
    }
  } catch (error) {
    args.replyPort.send({'type': 'error', 'message': error.toString()});
    await engine?.close();
    commandPort.close();
  }
}

final class _RelayEngine {
  _RelayEngine._(
    this._server,
    this._proxy,
    this._target,
    this._isolated,
    this._onStats,
    this._onClosed,
  );

  final ServerSocket _server;
  final ProxySettings _proxy;
  final _Target _target;
  final bool _isolated;
  final void Function(ProxyRelayStats)? _onStats;
  final void Function()? _onClosed;
  final _dnsCache = _DnsCache();
  final _connections = <_Connection>{};

  int _totalConnections = 0;
  int _failedConnections = 0;
  int? _lastHandshakeMs;
  bool _closing = false;
  Future<void>? _closed;

  int get port => _server.port;
  bool get isClosed => _closing;

  ProxyRelayStats get stats => ProxyRelayStats(
    activeConnections: _connections.length,
    totalConnections: _totalConnections,
    failedConnections: _failedConnections,
    lastHandshakeMs: _lastHandshakeMs,
    isolated: _isolated,
  );

  static Future<_RelayEngine> start({
    required ProxySettings settings,
    required _Target target,
    required bool isolated,
    void Function(ProxyRelayStats)? onStats,
    void Function()? onClosed,
  }) async {
    final server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      backlog: DeviceProxyRelay._maxConnections,
    );
    final engine = _RelayEngine._(
      server,
      settings,
      target,
      isolated,
      onStats,
      onClosed,
    );
    server.listen(
      engine._accept,
      onError: (Object _) => unawaited(engine.close()),
      onDone: () => unawaited(engine.close()),
    );
    return engine;
  }

  void _emitStats() {
    _onStats?.call(stats);
  }

  void _accept(Socket client) {
    if (_closing || _connections.length >= DeviceProxyRelay._maxConnections) {
      client.destroy();
      return;
    }
    _enableTcpNoDelay(client);
    _totalConnections++;
    final connection = _Connection(
      client: client,
      proxy: _proxy,
      target: _target,
      dnsCache: _dnsCache,
      onHandshakeEstablished: (ms) {
        _lastHandshakeMs = ms;
        _emitStats();
      },
      onHandshakeFailed: () {
        _failedConnections++;
        _emitStats();
      },
    );
    _connections.add(connection);
    _emitStats();
    unawaited(
      connection.run().whenComplete(() {
        _connections.remove(connection);
        _emitStats();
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
    try {
      await _server.close();
    } catch (_) {
      // Server socket may already be closed.
    }
    _emitStats();
    _onClosed?.call();
  }
}

void _enableTcpNoDelay(Socket socket) {
  try {
    socket.setOption(SocketOption.tcpNoDelay, true);
  } catch (_) {
    // Ignore on socket implementations that do not expose TCP_NODELAY.
  }
}

/// 60-second IPv4-first DNS cache to avoid per-CONNECT DNS stalls on mobile
/// networks where dual-stack IPv6 lookup or Happy Eyeballs adds latency.
final class _DnsCache {
  static const _ttl = Duration(seconds: 60);
  static const _maxEntries = 32;

  final _entries =
      <String, ({List<InternetAddress> addresses, DateTime expiresAt})>{};

  Future<List<InternetAddress>> resolve(String host) async {
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return [literal];

    final now = DateTime.now();
    final cached = _entries[host];
    if (cached != null && now.isBefore(cached.expiresAt)) {
      return cached.addresses;
    }

    final resolved = await InternetAddress.lookup(host);
    if (resolved.isEmpty) {
      throw SocketException('Failed host lookup: $host');
    }
    final ordered = [
      for (final addr in resolved)
        if (addr.type == InternetAddressType.IPv4) addr,
      for (final addr in resolved)
        if (addr.type != InternetAddressType.IPv4) addr,
    ];
    if (_entries.length >= _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _entries[host] = (addresses: ordered, expiresAt: now.add(_ttl));
    return ordered;
  }

  void invalidate(String host) {
    _entries.remove(host);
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
  _Connection({
    required Socket client,
    required ProxySettings proxy,
    required _Target target,
    required _DnsCache dnsCache,
    required void Function(int ms) onHandshakeEstablished,
    required void Function() onHandshakeFailed,
  }) : _client = client,
       _proxy = proxy,
       _target = target,
       _dnsCache = dnsCache,
       _onHandshakeEstablished = onHandshakeEstablished,
       _onHandshakeFailed = onHandshakeFailed;

  static const _handshakeTimeout = Duration(seconds: 15);
  static final _requestLine = RegExp(r'^CONNECT ([^ ]+) HTTP/1\.[01]$');
  static final _responseLine = RegExp(r'^HTTP/1\.[01] ([0-9]{3})(?: |$)');

  final Socket _client;
  final ProxySettings _proxy;
  final _Target _target;
  final _DnsCache _dnsCache;
  final void Function(int ms) _onHandshakeEstablished;
  final void Function() _onHandshakeFailed;

  ConnectionTask<Socket>? _pending;
  Socket? _upstream;
  _SocketChannel? _clientChannel;
  _SocketChannel? _upstreamChannel;
  bool _disposed = false;

  Future<void> run() async {
    final stopwatch = Stopwatch()..start();
    final timeout = Timer(_handshakeTimeout, dispose);
    var established = false;
    try {
      final clientChannel = _clientChannel = _SocketChannel(_client);
      final request = _requestLine.firstMatch(
        await clientChannel.readStartLine(),
      );
      if (request == null) {
        _onHandshakeFailed();
        await _reject('400 Bad Request');
        return;
      }
      if (request.group(1)!.toLowerCase() != _target.authority) {
        _onHandshakeFailed();
        await _reject('403 Forbidden');
        return;
      }

      final upstream = await _connectUpstream();
      final upstreamChannel = _upstreamChannel = _SocketChannel(upstream);
      if (_proxy.kind == ProxyKind.socks5) {
        await _connectSocks(upstream, upstreamChannel);
      } else {
        await _connectHttp(upstream, upstreamChannel);
      }

      _client.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
      await _client.flush();
      established = true;
      timeout.cancel();
      stopwatch.stop();
      _onHandshakeEstablished(stopwatch.elapsedMilliseconds);

      // Direct event-driven forwarding with bounded high-water backpressure
      // and graceful half-close (preserves HTTP/2 pooling & after-eof drains).
      final clientToUpstream = clientChannel.pipeTo(upstream);
      final upstreamToClient = upstreamChannel.pipeTo(_client);
      await Future.wait([clientToUpstream, upstreamToClient]);
    } catch (_) {
      if (!established) {
        _onHandshakeFailed();
        if (!_disposed) {
          await _reject('502 Bad Gateway');
        }
      }
    } finally {
      timeout.cancel();
      dispose();
    }
  }

  Future<Socket> _connectUpstream() async {
    final host = ProxySettings.normalizeHost(_proxy.host);
    final addresses = await _dnsCache.resolve(host);
    Socket? tcpSocket;
    Object? lastError;

    for (var i = 0; i < addresses.length; i++) {
      final addr = addresses[i];
      try {
        tcpSocket = await _connectAddress(addr, _proxy.port);
        break;
      } catch (error) {
        lastError = error;
        if (_disposed) rethrow;
        if (i == 0) _dnsCache.invalidate(host);
      }
    }
    if (tcpSocket == null) {
      throw lastError ?? const _ProxyFailure();
    }
    _enableTcpNoDelay(tcpSocket);

    if (_proxy.kind == ProxyKind.https) {
      try {
        // Secure the TCP socket using the original hostname so TLS SNI and
        // certificate SAN validation remain intact even when connected by IP.
        final secure = await SecureSocket.secure(
          tcpSocket,
          host: host,
          supportedProtocols: const ['http/1.1'],
        );
        if (_disposed) {
          secure.destroy();
          throw const _ProxyFailure();
        }
        return _upstream = secure;
      } catch (_) {
        tcpSocket.destroy();
        rethrow;
      }
    }
    return _upstream = tcpSocket;
  }

  Future<Socket> _connectAddress(InternetAddress address, int port) async {
    final task = await Socket.startConnect(address, port);
    if (_disposed) {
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
    return socket;
  }

  Future<void> _connectHttp(Socket upstream, _SocketChannel input) async {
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

  Future<void> _connectSocks(Socket upstream, _SocketChannel input) async {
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

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _clientChannel?.dispose();
    _upstreamChannel?.dispose();
    _client.destroy();
    _upstream?.destroy();
    _pending?.cancel();
  }
}

final class _ProxyFailure implements Exception {
  const _ProxyFailure();
}

/// Single-subscription socket reader that buffers only handshake bytes, then
/// switches to zero-overhead direct forwarding with 256 KiB high-water
/// pause/resume backpressure and graceful half-close.
final class _SocketChannel {
  _SocketChannel(Socket socket) {
    _subscription = socket.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: true,
    );
  }

  static const _headerLimit = 16384;
  static const _endOfHeaders = [13, 10, 13, 10];
  static const _backpressureHighWaterBytes = 256 * 1024;

  late final StreamSubscription<Uint8List> _subscription;
  final _queue = ListQueue<Uint8List>();
  Uint8List _chunk = Uint8List(0);
  int _offset = 0;

  Completer<void>? _waiter;
  bool _eof = false;
  Object? _error;
  bool _disposed = false;

  // Pipe-mode state (replaces StreamIterator + async* + addStream).
  Socket? _pipeDestination;
  Completer<void>? _pipeDone;
  int _unflushedBytes = 0;
  bool _flushing = false;
  Future<void>? _activeFlush;

  void _onData(Uint8List data) {
    if (_disposed || data.isEmpty) return;
    final destination = _pipeDestination;
    if (destination != null) {
      _forwardChunk(destination, data);
      return;
    }
    _queue.addLast(data);
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.complete();
    }
  }

  void _onError(Object error) {
    _error = error;
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.completeError(error);
    }
    _completePipe();
  }

  void _onDone() {
    _eof = true;
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.complete();
    }
    if (_pipeDestination != null) {
      _halfCloseDestination(_pipeDestination!);
    }
  }

  Future<void> _fill() async {
    while (_offset >= _chunk.length) {
      if (_queue.isNotEmpty) {
        _chunk = _queue.removeFirst();
        _offset = 0;
        return;
      }
      if (_error != null || _eof || _disposed) {
        throw const _ProxyFailure();
      }
      final waiter = _waiter ??= Completer<void>();
      await waiter.future;
    }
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

  Future<void> pipeTo(Socket destination) {
    final done = _pipeDone = Completer<void>();
    _pipeDestination = destination;

    if (_offset < _chunk.length) {
      _forwardChunk(destination, Uint8List.sublistView(_chunk, _offset));
      _chunk = Uint8List(0);
      _offset = 0;
    }
    while (_queue.isNotEmpty) {
      _forwardChunk(destination, _queue.removeFirst());
    }

    if (_error != null || _disposed) {
      _completePipe();
    } else if (_eof) {
      _halfCloseDestination(destination);
    }
    return done.future;
  }

  void _forwardChunk(Socket destination, Uint8List chunk) {
    if (_disposed) return;
    try {
      destination.add(chunk);
    } catch (_) {
      _completePipe();
      return;
    }
    _unflushedBytes += chunk.length;
    if (_unflushedBytes >= _backpressureHighWaterBytes && !_flushing) {
      _flushing = true;
      _subscription.pause();
      final flushing = destination.flush();
      _activeFlush = flushing;
      unawaited(
        flushing.then(
          (_) {
            _unflushedBytes = 0;
            _flushing = false;
            if (!_disposed && !_eof) {
              _subscription.resume();
            }
          },
          onError: (Object _) {
            _flushing = false;
            _completePipe();
          },
        ),
      );
    }
  }

  void _halfCloseDestination(Socket destination) {
    final pendingFlush = _activeFlush;
    Future<void> finish() async {
      try {
        if (pendingFlush != null) await pendingFlush;
        await destination.flush();
      } catch (_) {
        // Destination may already be closed.
      }
      try {
        await destination.close();
      } catch (_) {
        // Destination may already be closed.
      }
      _completePipe();
    }

    unawaited(finish());
  }

  void _completePipe() {
    final done = _pipeDone;
    if (done != null && !done.isCompleted) {
      done.complete();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_subscription.cancel());
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.completeError(const _ProxyFailure());
    }
    _completePipe();
  }
}
