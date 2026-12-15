import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/services/device_proxy_relay.dart';
import 'package:zremote/state/proxy_settings.dart';

final _worker = Uri.parse('https://worker.invalid:8443/p/example-room');
const _authority = 'worker.invalid:8443';

void main() {
  test(
    'HTTP CONNECT forwards Basic auth and coalesced bytes both ways',
    () async {
      final connected = _Fixture();
      final server = await connected.start((peer) async {
        final headers = await peer.readHeaders();
        expect(headers, startsWith('CONNECT $_authority HTTP/1.1\r\n'));
        expect(headers, contains('Host: $_authority\r\n'));
        expect(
          headers,
          contains(
            'Proxy-Authorization: Basic ${base64Encode(utf8.encode('user:secret'))}\r\n',
          ),
        );
        await peer.write(
          'HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n\r\nreply',
        );
        expect(await peer.readBytes(7), ascii.encode('payload'));
        expect(await peer.input.moveNext(), isFalse);
        await peer.write('after-eof');
      });
      final client = await _open(
        server,
        ProxyKind.http,
        username: 'user',
        password: 'secret',
      );
      await client.write(
        'CONNECT $_authority HTTP/1.1\r\nHost: $_authority\r\n\r\npayload',
      );
      expect(await client.readHeaders(), startsWith('HTTP/1.1 200 '));
      expect(await client.readBytes(5), ascii.encode('reply'));
      await client.socket.close();
      expect(await client.readBytes(9), ascii.encode('after-eof'));
      await connected.completed;
    },
  );

  test(
    'an unapproved host or port never opens an upstream connection',
    () async {
      final connected = _Fixture();
      final server = await connected.start(
        (_) async => fail('Unexpected proxy connection'),
      );
      for (final authority in ['other.invalid:8443', 'worker.invalid:443']) {
        final client = await _open(server, ProxyKind.http);
        await client.write('CONNECT $authority HTTP/1.1\r\n\r\n');
        expect(await client.readHeaders(), startsWith('HTTP/1.1 403 '));
      }
      expect(connected.accepted, 0);
    },
  );

  test('upstream HTTP refusal returns a generic failure', () async {
    final connected = _Fixture();
    final server = await connected.start((peer) async {
      await peer.readHeaders();
      await peer.write('HTTP/1.1 407 Secret detail\r\n\r\n');
    });
    final client = await _open(server, ProxyKind.http);
    await client.write('CONNECT $_authority HTTP/1.1\r\n\r\n');
    final headers = await client.readHeaders();
    expect(headers, startsWith('HTTP/1.1 502 '));
    expect(headers, isNot(contains('Secret')));
    await connected.completed;
  });

  test(
    'SOCKS5 uses RFC1929 and forwards the Worker hostname through the proxy',
    () async {
      final connected = _Fixture();
      final server = await connected.start((peer) async {
        expect(await peer.readBytes(3), [5, 1, 2]);
        await peer.writeBytes([5, 2]);
        final password = utf8.encode('密');
        expect(await peer.readBytes(4 + password.length), [
          1,
          1,
          117,
          password.length,
          ...password,
        ]);
        await peer.writeBytes([1, 0]);
        final host = ascii.encode(_worker.host);
        expect(await peer.readBytes(host.length + 7), [
          5,
          1,
          0,
          3,
          host.length,
          ...host,
          32,
          251,
        ]);
        await peer.writeBytes([
          5,
          0,
          0,
          1,
          0,
          0,
          0,
          0,
          0,
          0,
          ...ascii.encode('pong'),
        ]);
        expect(await peer.readBytes(4), ascii.encode('ping'));
      });
      final client = await _open(
        server,
        ProxyKind.socks5,
        username: 'u',
        password: '密',
      );
      await client.write('CONNECT $_authority HTTP/1.1\r\n\r\nping');
      expect(await client.readHeaders(), startsWith('HTTP/1.1 200 '));
      expect(await client.readBytes(4), ascii.encode('pong'));
      await connected.completed;
    },
  );

  test('SOCKS5 anonymous mode supports numeric targets', () async {
    final connected = _Fixture();
    final server = await connected.start((peer) async {
      expect(await peer.readBytes(3), [5, 1, 0]);
      await peer.writeBytes([5, 0]);
      expect(await peer.readBytes(10), [5, 1, 0, 1, 127, 0, 0, 1, 1, 187]);
      await peer.writeBytes([5, 0, 0, 3, 1, 120, 0, 0, 42]);
    });
    final client = await _open(
      server,
      ProxyKind.socks5,
      worker: Uri.parse('https://127.0.0.1'),
    );
    await client.write('CONNECT 127.0.0.1:443 HTTP/1.1\r\n\r\n');
    expect(await client.readHeaders(), startsWith('HTTP/1.1 200 '));
    expect(await client.readBytes(1), [42]);
    await connected.completed;
  });

  test(
    'HTTPS proxy begins TLS and rejects plaintext instead of falling back',
    () async {
      final connected = _Fixture();
      final server = await connected.start((peer) async {
        expect(await peer.readBytes(2), [22, 3]);
        await peer.write('HTTP/1.1 200 OK\r\n\r\n');
      });
      final client = await _open(server, ProxyKind.https);
      await client.write('CONNECT $_authority HTTP/1.1\r\n\r\n');
      expect(await client.readHeaders(), startsWith('HTTP/1.1 502 '));
      await connected.completed;
      expect(connected.accepted, 1);
    },
  );

  test(
    'HTTPS proxy validates the localhost certificate and tunnels both ways',
    () async {
      const fixture = 'test/fixtures/device_proxy_tls';
      final trust = await File('$fixture/test_ca.pem').readAsBytes();
      final serverContext = SecurityContext()
        ..useCertificateChainBytes(
          await File('$fixture/localhost_cert.pem').readAsBytes(),
        )
        ..usePrivateKeyBytes(
          await File('$fixture/localhost_key.pem').readAsBytes(),
        );
      // The test isolate trusts only this additional localhost CA, using the
      // same certificate validation path as the relay.
      SecurityContext.defaultContext.setTrustedCertificatesBytes(trust);
      final server = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        serverContext,
        supportedProtocols: const ['http/1.1'],
      );
      addTearDown(server.close);
      final connected = server.first.then((socket) async {
        final peer = _Peer(socket);
        try {
          final headers = await peer.readHeaders();
          expect(headers, startsWith('CONNECT $_authority HTTP/1.1\r\n'));
          expect(
            headers,
            contains('Proxy-Authorization: Basic dXNlcjpzZWNyZXQ=\r\n'),
          );
          await peer.write(
            'HTTP/1.1 200 Connection Established\r\n\r\nfrom-proxy',
          );
          expect(await peer.readBytes(11), ascii.encode('from-client'));
          await socket.close();
        } finally {
          socket.destroy();
        }
      });
      final client = await _client(
        await _relay(
          server.port,
          ProxyKind.https,
          username: 'user',
          password: 'secret',
        ),
      );
      await client.write('CON');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await client.write('NECT $_authority HTTP/1.1\r\n\r');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await client.write('\nfrom-client');
      expect(await client.readHeaders(), startsWith('HTTP/1.1 200 '));
      expect(await client.readBytes(10), ascii.encode('from-proxy'));
      await connected;
    },
  );

  test(
    'SOCKS5 rejects an authentication downgrade without trying the target',
    () async {
      final target = _Fixture();
      final targetServer = await target.start(
        (_) async => fail('Unexpected direct connection'),
      );
      final upstream = _Fixture();
      final upstreamServer = await upstream.start((peer) async {
        expect(await peer.readBytes(3), [5, 1, 2]);
        await peer.writeBytes([5, 0]);
        expect(await peer.input.moveNext(), isFalse);
      });
      final authority = '127.0.0.1:${targetServer.port}';
      final client = await _open(
        upstreamServer,
        ProxyKind.socks5,
        username: 'user',
        password: 'secret',
        worker: Uri.parse('https://$authority'),
      );
      await client.write('CONNECT $authority HTTP/1.1\r\n\r\n');
      expect(await client.readHeaders(), startsWith('HTTP/1.1 502 '));
      await upstream.completed;
      expect(upstream.accepted, 1);
      expect(target.accepted, 0);
    },
  );

  test(
    'closing the relay cancels both sockets during an unfinished handshake',
    () async {
      final connected = _Fixture();
      final waiting = Completer<void>();
      final server = await connected.start((peer) async {
        await peer.readHeaders();
        waiting.complete();
        expect(await peer.input.moveNext(), isFalse);
      });
      final relay = await _relay(server.port, ProxyKind.http);
      final client = await _client(relay);
      await client.write('CONNECT $_authority HTTP/1.1\r\n\r\n');
      await waiting.future;
      expect(relay.isClosed, isFalse);
      await relay.close();
      expect(relay.isClosed, isTrue);
      await connected.completed;
      expect(await client.input.moveNext(), isFalse);
    },
  );

  test(
    'HTTP/SOCKS5 relay runs in a background isolate and streams large payloads cleanly',
    () async {
      // 640 KiB exceeds the 256 KiB high-water mark so pause/resume backpressure
      // and direct Socket.listen forwarding are exercised end-to-end.
      final payload = List<int>.generate(640 * 1024, (i) => i & 255);
      final connected = _Fixture();
      final server = await connected.start((peer) async {
        await peer.readHeaders();
        await peer.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        final received = await peer.readBytes(payload.length);
        expect(received, payload);
        await peer.writeBytes(payload);
      });
      final relay = await _relay(server.port, ProxyKind.http);
      expect(relay.stats.isolated, isTrue);
      final client = await _client(relay);
      await client.write('CONNECT $_authority HTTP/1.1\r\n\r\n');
      expect(await client.readHeaders(), startsWith('HTTP/1.1 200 '));
      await client.writeBytes(payload);
      final echoed = await client.readBytes(payload.length);
      expect(echoed, payload);
      await client.socket.close();
      await connected.completed;
      // Allow isolate stats message to arrive on the main isolate.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(relay.stats.totalConnections, 1);
      expect(relay.stats.failedConnections, 0);
      expect(relay.stats.lastHandshakeMs, isNotNull);
    },
  );
}

Future<DeviceProxyRelay> _relay(
  int proxyPort,
  ProxyKind kind, {
  String? username,
  String? password,
  Uri? worker,
}) async {
  final relay = await DeviceProxyRelay.start(
    ProxySettings(
      kind: kind,
      host: InternetAddress.loopbackIPv4.address,
      port: proxyPort,
      username: username ?? '',
      password: password ?? '',
    ),
    worker ?? _worker,
  );
  addTearDown(relay.close);
  return relay;
}

Future<_Peer> _client(DeviceProxyRelay relay) async {
  final peer = _Peer(
    await Socket.connect(InternetAddress.loopbackIPv4, relay.port),
  );
  addTearDown(peer.socket.destroy);
  return peer;
}

Future<_Peer> _open(
  ServerSocket server,
  ProxyKind kind, {
  String? username,
  String? password,
  Uri? worker,
}) async => _client(
  await _relay(
    server.port,
    kind,
    username: username,
    password: password,
    worker: worker,
  ),
);

final class _Fixture {
  final _done = Completer<void>();
  var accepted = 0;

  Future<void> get completed => _done.future;

  Future<ServerSocket> start(Future<void> Function(_Peer) serve) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) async {
      accepted++;
      try {
        await serve(_Peer(socket));
        await socket.close();
        _done.complete();
      } catch (error, stack) {
        _done.completeError(error, stack);
      } finally {
        socket.destroy();
      }
    });
    return server;
  }
}

final class _Peer {
  _Peer(this.socket) : input = StreamIterator(socket.expand((bytes) => bytes));

  final Socket socket;
  final StreamIterator<int> input;

  Future<List<int>> readBytes(int length) async {
    final bytes = <int>[];
    for (var index = 0; index < length; index++) {
      if (!await input.moveNext()) {
        throw StateError('Unexpected socket closure');
      }
      bytes.add(input.current);
    }
    return bytes;
  }

  Future<String> readHeaders() async {
    var headers = '';
    while (!headers.endsWith('\r\n\r\n')) {
      headers += ascii.decode(await readBytes(1));
    }
    return headers;
  }

  Future<void> write(String value) => writeBytes(ascii.encode(value));

  Future<void> writeBytes(List<int> value) async {
    socket.add(value);
    await socket.flush();
  }
}
